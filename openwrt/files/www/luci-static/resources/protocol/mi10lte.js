'use strict';
'require form';
'require network';

// LuCI form for netifd's "mi10lte" protocol (/lib/netifd/proto/mi10lte.sh):
// mobile data over the Mi 10's SDX55 modem, on wwan0.

return network.registerProtocol('mi10lte', {
	getI18n: function() {
		return _('Mi 10 LTE modem');
	},

	getIfname: function() {
		return this._ubus('l3_device') || 'wwan0';
	},

	isFloating: function() {
		return true;
	},

	isVirtual: function() {
		return true;
	},

	getDevices: function() {
		return null;
	},

	containsDevice: function(ifname) {
		return (network.getIfnameOf(ifname) == this.getIfname());
	},

	renderFormOptions: function(s) {
		var o;

		o = s.taboption('general', form.Value, 'apn', _('APN'),
			_('Leave empty to use the network\'s default.'));
		o.validate = function(section_id, value) {
			if (value == null || value == '' || /^[A-Za-z0-9][A-Za-z0-9.-]*$/.test(value))
				return true;
			return _('Letters, digits, dots and dashes');
		};

		o = s.taboption('general', form.Value, 'username', _('Username'),
			_('Only if the operator requires one.'));

		o = s.taboption('general', form.Value, 'password', _('Password'));
		o.password = true;

		o = s.taboption('general', form.ListValue, 'auth', _('Authentication'),
			_('Used only with a username.'));
		o.value('', _('PAP or CHAP'));
		o.value('pap', 'PAP');
		o.value('chap', 'CHAP');
	}
});
