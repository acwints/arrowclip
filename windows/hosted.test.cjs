const test = require('node:test');
const assert = require('node:assert/strict');
const { approvalUrl, upload } = require('./hosted.cjs');

test('browser pairing binds the platform and code to Arrowclip', () => {
  const uri = 'https://arrowclip.com/app/?user_code=ABCD&platform=windows';
  const check = url => approvalUrl({ user_code: 'ABCD', verification_uri_complete: url });
  assert.equal(check(uri), uri);
  for (const url of [uri.replace('ABCD', 'ABCE'), uri.replace('arrowclip.com', 'example.com'), uri + '&next=/']) {
    assert.throws(() => check(url));
  }
});

test('resume reads only missing bytes without sending the app session', async () => {
  const bytes = Buffer.from('ABCDEFGHIJK');
  const file = {
    stat: async () => ({ size: bytes.length }),
    read: async (buffer, off, n, start) => ({ bytesRead: bytes.copy(buffer, off, start, start + Math.min(n, 2)) }),
  };
  const bodies = [];
  const plan = { partSize: 4, parts: [2, 3].map(number => ({ number, url: 'https://bucket.example/' + number })) };
  await upload(file, plan, async (url, options) => {
    assert.equal(options.headers, undefined);
    assert.equal(options.redirect, 'error');
    bodies.push(options.body.toString());
    return new Response(null);
  });
  assert.deepEqual(bodies, ['EFGH', 'IJK']);
  await assert.rejects(upload(file, plan, async () => new Response(null, { status: 403 })), /interrupted/);
});
