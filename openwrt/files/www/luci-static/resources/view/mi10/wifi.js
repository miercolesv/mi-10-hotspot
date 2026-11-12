'use strict';
'require view';
'require form';
'require ui';

// The Wi-Fi access point of the Mi 10 (UCI "mi10wifi", read by
// /usr/libexec/mi10/wifi-up). OpenWrt's own Wireless page needs netifd's
// wireless stack, which can't drive this phone's Wi-Fi driver.

return view.extend({
	render: function() {
		var m, s, o;

		m = new form.Map('mi10wifi', _('Wireless'),
			_('The phone\'s Wi-Fi access point. Saving restarts it: devices on Wi-Fi drop for a few seconds and must reconnect, with the new name or password if you changed them.') + '<br />' +
			_('Changes last until the phone reboots. To keep them, build the image with WIFI_SSID, WIFI_PSK, WIFI_BAND and WIFI_COUNTRY.'));

		s = m.section(form.NamedSection, 'ap', 'ap');
		s.addremove = false;

		o = s.option(form.Value, 'ssid', _('Network name (SSID)'));
		o.datatype = 'maxlength(32)';
		o.rmempty = false;

		o = s.option(form.Value, 'key', _('Password'), _('WPA2, 8 to 63 characters'));
		o.password = true;
		o.datatype = 'wpakey';
		o.rmempty = false;

		o = s.option(form.ListValue, 'band', _('Band'),
			_('2.4 GHz reaches further and uses less power; 5 GHz is faster at short range.'));
		o.value('2g', _('2.4 GHz'));
		o.value('5g', _('5 GHz'));
		o.default = '2g';

		o = s.option(form.ListValue, 'channel_2g', _('Channel'));
		for (var c = 1; c <= 13; c++)
			o.value(String(c));
		o.default = '6';
		o.depends('band', '2g');
		o.retain = true;

		o = s.option(form.ListValue, 'channel_5g', _('Channel'),
			_('36 to 48, 80 MHz wide. These need no radar detection.'));
		['36', '40', '44', '48'].forEach(function(c) { o.value(c); });
		o.default = '36';
		o.depends('band', '5g');
		o.retain = true;

		o = s.option(form.Value, 'country', _('Country code'),
			_('Two-letter code of the country the phone is in. Sets the allowed channels and power. Empty: the driver\'s world default, which allows fewer channels.'));
		o.optional = true;
		o.validate = function(section_id, value) {
			return (!value || /^[A-Z]{2}$/.test(value)) ? true : _('Two capital letters');
		};

		return m.render();
	},

	// Apply without LuCI's rollback check: when the browser is on this
	// Wi-Fi, it loses the connection while the access point restarts, and
	// LuCI would then undo the change.
	handleSaveApply: function(ev, mode) {
		return this.handleSave(ev).then(function() {
			ui.changes.apply(false);
		});
	}
});
