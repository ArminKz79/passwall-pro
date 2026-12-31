'use strict';
'require view';

return view.extend({
	render: function() {
		/* hand the LuCI session to the panel so no second login is needed */
		var sid = (L.env && L.env.sessionid) || '';
		var f = E('iframe', {
			src: '/passwallpro/#sid=' + sid,
			style: 'width:100%;height:calc(100vh - 150px);border:0;border-radius:8px;display:block'
		});
		/* fit the panel exactly into the visible screen below the LuCI header, so its bottom bar (with the labels) is never pushed off-screen on phones */
		var fit = function() {
			if (!f.isConnected) return;
			var top = f.getBoundingClientRect().top + (window.pageYOffset || 0);
			f.style.height = Math.max(420, (window.innerHeight || document.documentElement.clientHeight) - top - 6) + 'px';
		};
		window.addEventListener('resize', fit);
		window.addEventListener('orientationchange', fit);
		[0, 300, 1000, 2500].forEach(function(t) { setTimeout(fit, t); });
		return f;
	},
	handleSave: null,
	handleSaveApply: null,
	handleReset: null
});
