(function () {
  function setupCalendar() {
    const calendar = document.querySelector('[data-calendar]');
    if (!calendar || calendar.dataset.ready) return;
    calendar.dataset.ready = 'true';
    const select = calendar.querySelector('select');
    const output = calendar.querySelector('output');
    const days = Array.from(calendar.querySelectorAll('[data-day]'));
    if (!days.length || !select.options.length) return;

    function show(day) {
      days.forEach(button => {
        button.tabIndex = button === day ? 0 : -1;
        button.setAttribute('aria-pressed', String(button === day));
      });
      output.textContent = day.getAttribute('aria-label');
    }

    function draw() {
      const values = days.map(day => Number(day.dataset.values.split(',')[select.value]));
      const peak = Math.max(...values);
      const label = select.selectedOptions[0].textContent;
      days.forEach((day, i) => {
        day.dataset.level = values[i] > 0 ? Math.ceil(4 * Math.sqrt(values[i] / peak)) : 0;
        day.setAttribute('aria-label', day.dataset.day + ' · ' + label + ' · ' + values[i].toLocaleString());
      });
      show(days[values.indexOf(peak)]);
    }

    select.addEventListener('change', draw);
    calendar.addEventListener('click', event => {
      if (event.target.dataset.day) show(event.target);
    });
    calendar.addEventListener('keydown', event => {
      const step = { ArrowLeft: -7, ArrowRight: 7, ArrowDown: 1, ArrowUp: -1 }[event.key];
      if (!step || !event.target.dataset.day) return;
      event.preventDefault();
      const next = days[days.indexOf(event.target) + step];
      if (next) {
        show(next);
        next.focus();
      }
    });
    draw();
  }
  document.addEventListener('DOMContentLoaded', setupCalendar);
  document.addEventListener('turbolinks:load', setupCalendar);
  setupCalendar();
})();
