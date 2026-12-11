/**
 * 仓库外的定时器：Cloudflare Cron Trigger → GitHub workflow_dispatch
 *
 * 为什么需要它：
 *   GitHub 的 schedule 是 best-effort。这个仓库实测被降到约 2 次/天
 *   （富途给 8 个点、12 个点都一样，实际间隔 11~19 小时，还普遍晚 1~2 小时；
 *   网站签到一天一个点，实际晚 12 小时才跑），加 cron 点数不会提高执行次数。
 *   workflow_dispatch 走的是普通事件队列，秒级建 run，不经过那个积压的调度器。
 *
 * 怎么加任务：在下面的 SCHEDULE 里给某条 cron 加一项 { workflow: 'xxx.yml' }，
 *   需要 input 就再给 inputs —— 不用改其他代码。
 *
 * 密钥：
 *   GH_TOKEN      fine-grained PAT，仅 EchoHeim/GithubAction + Actions: Read and write
 *   TRIGGER_KEY   可选，手动触发用的口令；不设则 /run 一律 401（只能靠 cron 跑）
 */

const OWNER = 'EchoHeim';
const REPO = 'GithubAction';
const DEFAULT_REF = 'master';

/**
 * cron（UTC）→ 到点该触发谁。scheduled() 的 event.cron 就是命中的那条字符串，
 * 所以这里直接拿它当 key，不用自己算时间。
 */
const SCHEDULE = {
  // 富途种子：UTC 1/4/7/10/13/16/19/22 点 7 分 = 北京 09/12/15/18/21/00/03/06 点，8 次/天
  '7 1,4,7,10,13,16,19,22 * * *': [{ workflow: 'futu_seed.yml' }],

  // 网站签到：UTC 01:00 = 北京 09:00，一天一次
  // inputs.site 传 'scheduled' 而不是 'all'：check_in.yml 里 V2EX / 掘金的条件是
  // `event_name == 'schedule' || inputs.site == 'all' || ...`，而 'all' 还会把
  // 已停的学习强国（token 过期）一起带上、每天白白红一次。'scheduled' 等价于
  // 原来的定时口径，但不含 xuexi。
  '0 1 * * *': [{ workflow: 'check_in.yml', inputs: { site: 'scheduled' } }],
};

function dispatchUrl(workflow) {
  return `https://api.github.com/repos/${OWNER}/${REPO}/actions/workflows/${workflow}/dispatches`;
}

/** 打一次 dispatch；成功 = 204 无响应体 */
async function dispatch(env, job, reason) {
  const payload = { ref: job.ref || DEFAULT_REF };
  if (job.inputs) payload.inputs = job.inputs;

  const res = await fetch(dispatchUrl(job.workflow), {
    method: 'POST',
    headers: {
      authorization: `Bearer ${env.GH_TOKEN}`,
      accept: 'application/vnd.github+json',
      'content-type': 'application/json',
      'x-github-api-version': '2022-11-28',
      'user-agent': 'github-cron-worker',
    },
    body: JSON.stringify(payload),
  });

  const record = {
    reason,
    workflow: job.workflow,
    at: new Date().toISOString(),
    status: res.status,
    ok: res.ok,
  };
  if (!res.ok) {
    // 401/403 = token 过期或权限不够，404 = workflow 文件名/分支不对 —— 留证据给 wrangler tail 看
    record.detail = (await res.text()).slice(0, 300);
  }
  console.log(JSON.stringify(record));
  return record;
}

/** 网络抖动就再试一次，别为了一次 502 白丢一班 */
async function dispatchWithRetry(env, job, reason) {
  const first = await dispatch(env, job, reason);
  if (first.ok) return first;
  await new Promise((resolve) => setTimeout(resolve, 2000));
  return dispatch(env, job, `${reason}:retry`);
}

async function runJobs(env, jobs, reason) {
  const results = [];
  for (const job of jobs) {
    results.push(await dispatchWithRetry(env, job, reason));
  }
  return results;
}

export default {
  async scheduled(event, env, ctx) {
    const jobs = SCHEDULE[event.cron];
    if (!jobs) {
      // cron 和 SCHEDULE 的 key 对不上——多半是改了 wrangler.toml 忘了同步这里
      console.log(JSON.stringify({ reason: 'unmapped-cron', cron: event.cron }));
      return;
    }
    ctx.waitUntil(runJobs(env, jobs, `cron:${event.cron}`));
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

      const target = url.searchParams.get('target');
      const jobs = target
        ? Object.values(SCHEDULE)
            .flat()
            .filter((job) => job.workflow.includes(target))
        : Object.values(SCHEDULE).flat();

      if (jobs.length === 0) {
        return new Response(`no workflow matches target=${target}\n`, { status: 404 });
      }

      const results = await runJobs(env, jobs, 'manual');
      const ok = results.every((r) => r.ok);
      return new Response(JSON.stringify(results) + '\n', {
        status: ok ? 200 : 502,
        headers: { 'content-type': 'application/json' },
      });
    }

    const lines = [
      'github-cron worker',
      `repo: ${OWNER}/${REPO}`,
      '',
      'cron:',
      ...Object.entries(SCHEDULE).map(
        ([cron, jobs]) => `  ${cron}  ->  ${jobs.map((j) => j.workflow).join(', ')}`,
      ),
      '',
      'GET /health                       存活检查',
      'GET /run?key=xxx                  立刻触发全部任务',
      'GET /run?key=xxx&target=check_in  只触发名字里含 check_in 的',
      '',
    ];
    return new Response(lines.join('\n'), {
      headers: { 'content-type': 'text/plain; charset=utf-8' },
    });
  },
};
