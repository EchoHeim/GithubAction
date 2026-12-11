/**
 * 不上 Cloudflare、不碰 token 的离线自检：
 *   node test/dispatch.test.mjs
 *
 * 只验"发出去的那一发请求长什么样"——URL、方法、鉴权头、body（含 check_in 的 inputs）、
 * cron → workflow 的映射、失败重试、/run 的口令与 target 过滤。
 * 真正的 GitHub 调用要等部署后打 /run?key= 验。
 */

import assert from 'node:assert/strict';
import worker from '../src/index.js';

const calls = [];
const pending = [];
const env = { GH_TOKEN: 'ghp_fake_for_test', TRIGGER_KEY: 'let-me-in' };
const ctx = { waitUntil: (p) => pending.push(p) };

function stubFetch(status, body = '') {
  globalThis.fetch = async (url, init) => {
    calls.push({ url: String(url), init });
    return { status, ok: status >= 200 && status < 300, text: async () => body };
  };
}

function reset() {
  calls.length = 0;
  pending.length = 0;
}

async function fireCron(cron) {
  await worker.scheduled({ cron }, env, ctx);
  await Promise.all(pending);
}

// 1. 富途那一班 → futu_seed.yml，body 只有 ref
reset();
stubFetch(204);
await fireCron('7 1,4,7,10,13,16,19,22 * * *');
assert.equal(calls.length, 1);
assert.equal(
  calls[0].url,
  'https://api.github.com/repos/EchoHeim/GithubAction/actions/workflows/futu_seed.yml/dispatches',
);
assert.equal(calls[0].init.method, 'POST');
assert.equal(calls[0].init.headers.authorization, 'Bearer ghp_fake_for_test');
assert.equal(calls[0].init.headers.accept, 'application/vnd.github+json');
assert.deepEqual(JSON.parse(calls[0].init.body), { ref: 'master' });

// 2. 签到那一班 → check_in.yml，且必须带 site=scheduled（带 all 会把停掉的学习强国拽起来）
reset();
stubFetch(204);
await fireCron('0 1 * * *');
assert.equal(calls.length, 1);
assert.equal(
  calls[0].url,
  'https://api.github.com/repos/EchoHeim/GithubAction/actions/workflows/check_in.yml/dispatches',
);
assert.deepEqual(JSON.parse(calls[0].init.body), {
  ref: 'master',
  inputs: { site: 'scheduled' },
});

// 3. 没映射的 cron → 一个请求都不发（只打日志）
reset();
stubFetch(204);
await fireCron('*/5 * * * *');
assert.equal(calls.length, 0, '未映射的 cron 不该触发任何 workflow');

// 4. 上游失败（token 过期）→ 重试一次
reset();
stubFetch(401, '{"message":"Bad credentials"}');
await fireCron('0 1 * * *');
assert.equal(calls.length, 2, '失败应该重试一次');

// 5. /run 没口令 → 401，不发请求
reset();
let res = await worker.fetch(new Request('https://w.example/run'), env);
assert.equal(res.status, 401);
assert.equal(calls.length, 0);

// 6. /run 口令错 → 401
res = await worker.fetch(new Request('https://w.example/run?key=nope'), env);
assert.equal(res.status, 401);
assert.equal(calls.length, 0);

// 7. /run 不带 target → 两个 workflow 都打
reset();
stubFetch(204);
res = await worker.fetch(new Request('https://w.example/run?key=let-me-in'), env);
assert.equal(res.status, 200);
assert.equal(calls.length, 2);
assert.deepEqual(
  calls.map((c) => c.url.split('/workflows/')[1].split('/')[0]),
  ['futu_seed.yml', 'check_in.yml'],
);

// 8. /run?target=check_in → 只打签到
reset();
res = await worker.fetch(new Request('https://w.example/run?key=let-me-in&target=check_in'), env);
assert.equal(res.status, 200);
assert.equal(calls.length, 1);
assert.ok(calls[0].url.includes('check_in.yml'));

// 9. /run?target=不存在 → 404，不发请求
reset();
res = await worker.fetch(new Request('https://w.example/run?key=let-me-in&target=nope'), env);
assert.equal(res.status, 404);
assert.equal(calls.length, 0);

// 10. 有一个失败就整体 502（curl 一眼看出红）
reset();
stubFetch(404, '{"message":"Not Found"}');
res = await worker.fetch(new Request('https://w.example/run?key=let-me-in&target=futu_seed'), env);
assert.equal(res.status, 502);

// 11. /health 不触发
reset();
res = await worker.fetch(new Request('https://w.example/health'), env);
assert.equal(res.status, 200);
assert.equal(calls.length, 0);

console.log('ok - 11 项全过：两个 cron 的映射 / inputs / 未映射不触发 / 重试 / 口令 / target 过滤 / 状态码');
