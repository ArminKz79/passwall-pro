'use strict';
'require view';

return view.extend({
	render: function() {
		/* hand the LuCI session to the panel so no second login is needed */
		var sid = (L.env && L.env.sessionid) || '';
		return E('iframe', {
			src: '/passwallpro/#sid=' + sid,
			style: 'width:100%;height:88vh;border:0;border-radius:8px'
		});
	},
	handleSave: null,
	handleSaveApply: null,
	handleReset: null
});
