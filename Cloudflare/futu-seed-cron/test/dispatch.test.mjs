/**
 * 不上 Cloudflare、不碰 token 的离线自检：
 *   node test/dispatch.test.mjs
 *
 * 只验"发出去的那一发请求长什么样"——URL、方法、鉴权头、body、状态码映射，
 * 以及 /run 的口令校验。真正的 GitHub 调用要等部署后打 /run?key= 验。
 */

import assert from 'node:assert/strict';
import worker from '../src/index.js';

const calls = [];

function stubFetch(status, body = '') {
  globalThis.fetch = async (url, init) => {
    calls.push({ url: String(url), init });
    return { status, ok: status >= 200 && status < 300, text: async () => body };
  };
}

const env = { GH_TOKEN: 'ghp_fake_for_test', TRIGGER_KEY: 'let-me-in' };
const ctx = { waitUntil: (p) => pending.push(p) };
const pending = [];

// 1. cron 触发 → POST dispatches，204 视为成功
stubFetch(204);
await worker.scheduled({ cron: '7 1,4,7,10,13,16,19,22 * * *' }, env, ctx);
await Promise.all(pending);

assert.equal(calls.length, 1, 'cron 应该只打一次（204 不该重试）');
assert.equal(
  calls[0].url,
  'https://api.github.com/repos/EchoHeim/GithubAction/actions/workflows/futu_seed.yml/dispatches',
);
assert.equal(calls[0].init.method, 'POST');
assert.equal(calls[0].init.headers.authorization, 'Bearer ghp_fake_for_test');
assert.equal(calls[0].init.headers.accept, 'application/vnd.github+json');
assert.deepEqual(JSON.parse(calls[0].init.body), { ref: 'master' });

// 2. 失败（401 token 过期）→ 重试一次，两次都记下来
calls.length = 0;
pending.length = 0;
stubFetch(401, '{"message":"Bad credentials"}');
await worker.scheduled({ cron: '* * * * *' }, env, ctx);
await Promise.all(pending);
assert.equal(calls.length, 2, '5xx/401 应该重试一次');

// 3. /run 没口令 → 401 且不发请求
calls.length = 0;
let res = await worker.fetch(new Request('https://worker.example/run'), env);
assert.equal(res.status, 401);
assert.equal(calls.length, 0);

// 4. /run 口令错 → 401
res = await worker.fetch(new Request('https://worker.example/run?key=nope'), env);
assert.equal(res.status, 401);
assert.equal(calls.length, 0);

// 5. /run 口令对 → 触发并回 200
stubFetch(204);
res = await worker.fetch(new Request('https://worker.example/run?key=let-me-in'), env);
assert.equal(res.status, 200);
assert.equal(calls.length, 1);

// 6. /run 上游失败 → 502（让 curl 一眼看出红）
stubFetch(404, '{"message":"Not Found"}');
res = await worker.fetch(new Request('https://worker.example/run?key=let-me-in'), env);
assert.equal(res.status, 502);

// 7. /health 不触发
calls.length = 0;
res = await worker.fetch(new Request('https://worker.example/health'), env);
assert.equal(res.status, 200);
assert.equal(calls.length, 0);

console.log('ok - 7 项全过：URL / 方法 / 鉴权头 / body / 重试 / 口令 / 状态码映射');
