// Lleva /a/<ruta> a argos://<ruta>. Con Argos instalado, el iPhone abre el enlace universal
// sin pasar por aquí; esta página es para el navegador del Mac o cuando iOS no lo intercepta.
(function () {
  var path = location.pathname.replace(/^\/a\//, "").replace(/\/+$/, "");
  if (!/^[A-Za-z0-9._\/-]{1,200}$/.test(path) || path.indexOf("..") !== -1) return;
  var target = "argos://" + path;
  var button = document.getElementById("open");
  button.href = target;
  button.hidden = false;
  location.replace(target);
})();
