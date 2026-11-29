import test from 'node:test';
import assert from 'node:assert/strict';
import {compareChromium} from './engine-watch.mjs';

test('equal', () => assert.equal(compareChromium('156.0.8078.88', '156.0.8078.88'), 0));
test('newer patch is numeric', () => {
  assert.equal(compareChromium('156.0.8078.88', '156.0.8078.109'), -1);
  assert.equal(compareChromium('156.0.8078.109', '156.0.8078.88'), 1);
});
test('newer major', () => assert.equal(compareChromium('156.0.8078.88', '158.0.1.1'), -1));
test('pinned ahead of the index', () => assert.equal(compareChromium('159.0.1.1', '158.0.8127.89'), 1));
test('malformed versions throw', () => {
  for (const bad of ['', '156', '156.0.8078', 'a.b.c.d', '156.0.8078.88.1', undefined, null])
    assert.throws(() => compareChromium(bad, '156.0.8078.88'), /Malformed/);
  assert.throws(() => compareChromium('156.0.8078.88', 'x'), /Malformed/);
});
