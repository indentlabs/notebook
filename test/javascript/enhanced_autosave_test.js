const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');

const script = fs.readFileSync(path.join(__dirname, '../../app/assets/javascripts/enhanced_autosave.js'), 'utf8');

const templateScript = fs.readFileSync(path.join(__dirname, '../../app/javascript/packs/template_editor.js'), 'utf8');

// One editor form, with controllable AJAX completions and cross-tab notifications.
function editor() {
  const requests = [], beacons = [], events = [], handlers = {};
  const form = { action: '/internal/text_field_update/42', method: 'post', isConnected: true };
  const field = { tagName: 'TEXTAREA', value: 'Original', dispatchEvent(event) { events.push(event.type); } };
  const document = { querySelector: () => form };
  const window = { showToast() {}, addEventListener(name, fn) { handlers[name] = fn; } };
  class BroadcastChannel {
    constructor(name) { this.name = name; window.channel ||= this; }
    postMessage(data) {
      if (this.name === window.channel.name) window.channel.onmessage({ data });
    }
    close() {}
  }
  window.BroadcastChannel = BroadcastChannel;
  function $(node) {
    return {
      0: node, length: 1,
      ready(fn) { fn(); },
      on(name, selector, fn) { handlers[name] = fn; },
      each(fn) { fn.call(form); },
      closest(selector) { return $(selector === 'form' ? form : null); },
      find() { return $(field); }, first() { return this; },
      filter(selector) { return $(selector.includes('textarea') ? field : null); },
      prop(key, value) { if (node) node[key] = value; },
      serialize() { return field.value; }, attr(key) { return node[key]; },
      addClass() { return this; }, removeClass() { return this; },
      text(value) { this.message = value; return this; },
      appendTo() { form.warning = this.message; },
      data(key, value) { if (value) node[key] = value; return node[key]; }
    };
  }
  $.extend = Object.assign;
  $.ajax = () => {
    const request = {};
    requests.push(request);
    for (const name of ['done', 'fail', 'always']) {
      request[name] = function(fn) { request[name] = fn; return request; };
    }
    return request;
  };
  vm.runInNewContext(script, {
    window, document, $, BroadcastChannel, CustomEvent, URLSearchParams,
    navigator: { sendBeacon(url) { beacons.push(url); } },
    setTimeout: fn => fn, clearTimeout() {}, console: { log() {} }
  });
  const template = { window: { BroadcastChannel, addEventListener() {} }, document: { addEventListener() {} }, BroadcastChannel };
  vm.runInNewContext(templateScript, template);
  const fire = name => handlers[name].call(field);
  fire('focus');
  field.value = 'Draft';
  return { fire, field, form, requests, beacons, events, handlers,
    notify: id => template.invalidateFields([id]) };
}

test('a template change stops idle, blur and exit saves for just the affected field', () => {
  const { fire, field, form, requests, beacons, notify, handlers } = editor();
  fire('input');
  notify('43');
  assert.ok(!field.readOnly);
  notify(42);
  field.autosaveIdleTimer();
  fire('blur');
  fire('pagehide');
  assert.equal(requests.length + beacons.length, 0);
  assert.ok(field.readOnly);
  assert.equal(field.value, 'Draft');
  assert.match(form.warning, /Copy/);
  assert.ok(handlers.beforeunload);
});

test('a stale response keeps the latest draft and cancels queued saves and beacons', () => {
  const { fire, field, requests, beacons } = editor();
  fire('blur');
  field.value = 'Newer draft';
  fire('blur');
  requests[0].fail({ status: 422, responseJSON: { code: 'stale_field' } });
  requests[0].always();
  fire('blur');
  fire('pagehide');
  assert.equal(requests.length, 1);
  assert.equal(beacons.length, 0);
  assert.equal(field.value, 'Newer draft');
  assert.ok(field.readOnly);
});

test('a late success cannot clear the template warning', () => {
  const { fire, notify, requests, events } = editor();
  fire('blur');
  notify(42);
  requests[0].done({});
  requests[0].always();
  assert.deepEqual(events, ['autosave:start', 'autosave:error']);
});

test('ordinary validation errors can still be corrected and saved', () => {
  const { fire, requests, field, events } = editor();
  fire('blur');
  requests[0].fail({ status: 422, responseJSON: { error: 'Invalid value' } });
  requests[0].always();
  field.value = 'Corrected';
  fire('blur');
  requests[1].done({});
  requests[1].always();
  assert.equal(events.at(-1), 'autosave:success');
});
