/**
 * 富途种子 · 外部定时 dispatch
 *
 * 为什么需要它：
 *   GitHub 的 schedule 是 best-effort，这个仓库实测被降到约 2 次/天
 *   （cron 给 8 个点、12 个点都一样，实际间隔 11~19 小时，还普遍晚 1~2 小时），
 *   加 cron 点数不会提高实际执行次数。
 *   而 workflow_dispatch 走的是普通事件队列，秒级建 run，不经过那个积压的调度器。
 *
 * 它做什么：
 *   Cloudflare Cron Trigger 到点 → POST 一次 GitHub 的 dispatches 接口 →
 *   futu_seed.yml 立刻开一个 run（event 显示为 workflow_dispatch）。
 *
 * 密钥：
 *   GH_TOKEN      fine-grained PAT，仅 EchoHeim/GithubAction + Actions: Read and write
 *   TRIGGER_KEY   可选，手动触发用的口令；不设则 /run 一律 401（只能靠 cron 跑）
 */

const OWNER = 'EchoHeim';
const REPO = 'GithubAction';
const WORKFLOW_FILE = 'futu_seed.yml';
const REF = 'master';

const DISPATCH_URL =
  `https://api.github.com/repos/${OWNER}/${REPO}/actions/workflows/${WORKFLOW_FILE}/dispatches`;

/** 打一次 dispatch；成功返回 {status:204, ok:true} */
async function trigger(env, reason) {
  const res = await fetch(DISPATCH_URL, {
    method: 'POST',
    headers: {
      authorization: `Bearer ${env.GH_TOKEN}`,
      accept: 'application/vnd.github+json',
      'content-type': 'application/json',
      'x-github-api-version': '2022-11-28',
      'user-agent': 'futu-seed-cron-worker',
    },
    body: JSON.stringify({ ref: REF }),
  });

  const record = { reason, at: new Date().toISOString(), status: res.status, ok: res.ok };
  if (!res.ok) {
    // 401/403 是 token 过期或权限不够，404 是 workflow 文件名/分支不对——留证据给 wrangler tail 看
    record.detail = (await res.text()).slice(0, 300);
  }
  console.log(JSON.stringify(record));
  return record;
}

/** cron 用：网络抖动就再试一次，别为了一次 502 白丢三小时 */
async function triggerWithRetry(env, reason) {
  const first = await trigger(env, reason);
  if (first.ok) return first;
  await new Promise((resolve) => setTimeout(resolve, 2000));
  return trigger(env, `${reason}:retry`);
}

export default {
  async scheduled(event, env, ctx) {
    ctx.waitUntil(triggerWithRetry(env, `cron:${event.cron}`));
  },

  async fetch(request, env) {
    const url = new URL(request.url);

    if (url.pathname === '/health') {
      return new Response('ok\n', { headers: { 'content-type': 'text/plain' } });
    }

    if (url.pathname === '/run') {
      if (!env.TRIGGER_KEY || url.searchParams.get('key') !== env.TRIGGER_KEY) {
        return new Response('unauthorized\n', { status: 401 });
      }
      const record = await trigger(env, 'manual');
      return new Response(JSON.stringify(record) + '\n', {
        status: record.ok ? 200 : 502,
        headers: { 'content-type': 'application/json' },
      });
    }

    return new Response(
      [
        'futu-seed dispatch worker',
        `target: ${REPO}/${WORKFLOW_FILE} @ ${REF}`,
        'GET /health         存活检查',
        'GET /run?key=xxx    立刻触发一次（需 TRIGGER_KEY）',
        '',
      ].join('\n'),
      { headers: { 'content-type': 'text/plain; charset=utf-8' } },
    );
  },
};
