const assert = require('node:assert/strict');
const fs = require('node:fs');

const source = fs.readFileSync('app/web/index.php', 'utf8');
const match = source.match(/function updateInventoryPollFrequency\(disks\) \{[\s\S]*?\n    \}/);
assert.ok(match, 'actual inventory polling function exists');

const calls = [];
let cleared = [];
let nextId = 1;
const fakeWindow = {
  setInterval(fn, milliseconds) {
    calls.push(milliseconds);
    return nextId++;
  },
  clearInterval(id) {
    cleared.push(id);
  }
};
const pollInventory = function () {};
const update = new Function('window', 'pollInventory',
  'var inventoryPollInterval = 3000; var inventoryPollTimer = 1; ' +
  match[0] +
  '; return function (disks) { updateInventoryPollFrequency(disks); ' +
  'return inventoryPollInterval; };'
)(fakeWindow, pollInventory);

const lockedBusy = [{process_check_required: true, process_in_use: true, process_check_complete: true}];
assert.equal(update(lockedBusy), 2000, 'process using a locked disk switches to two-second checks');
assert.deepEqual(calls, [2000]);
assert.deepEqual(cleared, [1]);

const lockedIdle = [{process_check_required: true, process_in_use: false, process_check_complete: true}];
assert.equal(update(lockedIdle), 3000, 'idle locked disk returns to normal refresh');
assert.deepEqual(calls, [2000, 3000]);
assert.deepEqual(cleared, [1, 2]);

const lockedUnknown = [{process_check_required: true, process_in_use: false, process_check_complete: false}];
assert.equal(update(lockedUnknown), 2000, 'incomplete process scan keeps two-second checks');

const ordinaryDisk = [{process_check_required: false, process_in_use: false, process_check_complete: true}];
assert.equal(update(ordinaryDisk), 3000, 'ordinary disks retain normal refresh');
console.log('PASS: locked disk polling switches to two seconds while busy or unknown');
