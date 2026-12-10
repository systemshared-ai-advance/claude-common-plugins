(function () {
  var button = document.getElementById("toc-toggle");
  button.hidden = false;
  button.addEventListener("click", function () {
    var collapsed = document.body.classList.toggle("toc-collapsed");
    button.setAttribute("aria-expanded", String(!collapsed));
  });
})();
